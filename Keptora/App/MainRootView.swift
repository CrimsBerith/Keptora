import KeptoraCore
import SwiftUI

struct MainRootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var store: StoreEntitlementController
    @EnvironmentObject private var archive: MacArchiveModel
    @Environment(\.openWindow) private var openWindow
    @State private var hoveredRoute: SidebarRoute?
    @State private var isDropTargeted: Bool = false
    @AppStorage(AppStorageKeys.macSourceSetupCompleted) private var sourceSetupCompleted = false
    @State private var startupSourcesPrepared = false
    @State private var showSourceSetup = false

    private let libraryRoutes: [SidebarRoute] = [.archive]
    private let cleanupRoutes: [SidebarRoute] = [.exact, .similar, .bursts, .screenshots, .videos, .review]
    private let activityRoutes: [SidebarRoute] = [.history]

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                brandHeader

                proHeader
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)

                // Scrolls when the window is short or text is large, so no route falls off the bottom.
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        sidebarSection("Library", routes: libraryRoutes)
                        sidebarSection("Smart Cleanup", routes: cleanupRoutes)
                        sidebarSection("Activity", routes: activityRoutes)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .padding(.horizontal, 9)
                }
            }
            .background(KeptoraSidebarBackdrop())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Workspace")
            // Wide enough for Turkish/German/French titles next to a count badge ("İnceleme Gerektiriyor 3").
            // The minimum also lifts sidebars saved at the old, narrower width.
            .navigationSplitViewColumnWidth(min: 232, ideal: 244, max: 300)
        } detail: {
            ZStack {
                KeptoraBackdrop()
                VStack(spacing: 0) {
                    MacSessionHealthBanner()
                    routeDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }.environmentObject(archive)

                if isDropTargeted {
                    ZStack {
                        Color.accentColor.opacity(0.08)
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10]))
                            .padding(14)
                        VStack(spacing: 10) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 46))
                                .foregroundStyle(Color.accentColor)
                            Text("Drop Folder to Connect")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.primary)
                        }
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                // Drops are delivered on the main thread.
                MainActor.assumeIsolated {
                    guard !providers.isEmpty else { return false }
                    // Sources can't change while a scan, cleanup or refresh runs; say so instead of ignoring the drop.
                    guard !archive.sourceControlsDisabled else {
                        archive.error = L10n.tr("Wait for the current scan or cleanup to finish, then drop the folder again.")
                        return false
                    }
                    let collector = MacFolderDropCollector(expected: providers.count) { urls in
                        handleDroppedURLs(urls)
                    }
                    for provider in providers {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            Task { @MainActor in collector.receive(url) }
                        }
                    }
                    return true
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 900, minHeight: 650)
        .background(MacMainWindowMarker())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keptora")
        .accessibilityIdentifier("keptora.root")
        .sheet(isPresented: store.paywallBinding(for: .main), onDismiss: {
            if !store.isLifetimeUnlocked {
                archive.clearPendingAuthorizedSelection()
            }
        }) {
            PaywallView().environmentObject(store)
        }
        .keptoraOnChange(of: store.isLifetimeUnlocked) { unlocked in
            if unlocked {
                archive.completePendingAuthorizedSelection()
            }
        }
        .sheet(isPresented: $showSourceSetup) {
            MacSourceSetupView(isStartupSetup: true).environmentObject(archive)
        }
        .task {
            await archive.restoreConnections()
            startupSourcesPrepared = true
            presentStartupIfNeeded()
        }
        .keptoraOnChange(of: sourceSetupCompleted) { _ in presentStartupIfNeeded() }
        .keptoraOnChange(of: navigation.selectedRoute) { newRoute in applyRoute(newRoute) }
        // The in-gallery Library view picker and a restored session change the gallery directly;
        // the sidebar follows so the highlighted route always matches what is shown.
        .keptoraOnChange(of: archive.galleryContext) { context in
            guard navigation.selectedRoute != .history else { return }
            let route = SidebarRoute.route(for: context)
            if route != navigation.selectedRoute { navigation.selectedRoute = route }
        }
        .onAppear {
            let open = openWindow
            navigation.openMainWindow = { open(id: "main") }
            // A session restored before this view appeared already set the gallery.
            let route = SidebarRoute.route(for: archive.galleryContext)
            if navigation.selectedRoute != .history, route != navigation.selectedRoute { navigation.selectedRoute = route }
        }
        .keptoraOnChange(of: scenePhase) { phase in
            if phase != .active { Task { await archive.flushState() } }
            else if startupSourcesPrepared { Task { await archive.refreshPhotosAccess() } }
        }
        .alert(Text(archive.errorAlertParts.title), isPresented: archive.errorBinding(for: .main)) {
            if archive.canRepairPersistence {
                Button("Save Current Session") { Task { await archive.repairPersistence() } }
            }
            Button("OK", role: .cancel) { archive.error = nil }
        } message: { if let detail = archive.errorAlertParts.detail { Text(detail) } }
    }

    private func presentStartupIfNeeded() {
        guard startupSourcesPrepared, !LaunchArguments.contains(LaunchArguments.portfolioUITesting),
              !store.isShowingPaywall else { return }
        if LibraryAccessPolicy.needsStartupSetup(introductionCompleted: true, setupCompleted: sourceSetupCompleted) {
            showSourceSetup = true
        }
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            KeptoraLogoMark(size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text("KEPTORA")
                    .font(.system(.headline, design: .rounded).weight(.bold))
                    .tracking(1.5)
                    .foregroundStyle(KeptoraDesign.accent)
                Text("Photo & video intelligence")
                    .font(.caption2)
                    .foregroundStyle(KeptoraDesign.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
    }

    private func sidebarSection(_ label: LocalizedStringKey, routes: [SidebarRoute]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .textCase(.uppercase)
                .font(.system(.caption2, design: .rounded, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(KeptoraDesign.secondaryInk)
                .padding(.horizontal, 18)
                .padding(.bottom, 2)
                .padding(.top, 10)
            ForEach(routes) { route in
                sidebarButton(route)
            }
        }
    }

    private func sidebarButton(_ route: SidebarRoute) -> some View {
        let isSelected = navigation.selectedRoute == route
        let isHovered  = hoveredRoute == route
        return Button {
            withAnimation(reduceMotion ? nil : KeptoraDesign.animFast) { selectRoute(route) }
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isSelected
                              ? AnyShapeStyle(KeptoraDesign.iconGradient)
                              : AnyShapeStyle(Color.primary.opacity(isHovered ? 0.10 : 0.06)))
                    Image(systemName: route.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .secondary)
                }
                .frame(width: 30, height: 30)
                .keptoraAnimation(KeptoraDesign.animFast, value: isSelected)
                Text(route.title)
                    .font(.system(.body, design: .rounded).weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                if let count = routeBadgeCount(route) {
                    Text(verbatim: "\(count)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? KeptoraDesign.accent : KeptoraDesign.secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            isSelected ? KeptoraDesign.accent.opacity(colorScheme == .dark ? 0.28 : 0.14) : Color.primary.opacity(0.06),
                            in: Capsule()
                        )
                }
                if isSelected {
                    Circle()
                        .fill(KeptoraDesign.cyan)
                        .frame(width: 6, height: 6)
                        .shadow(color: KeptoraDesign.cyan.opacity(0.7), radius: 4)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isSelected
                    ? (reduceTransparency ? KeptoraDesign.accent.opacity(0.24) : KeptoraDesign.accent.opacity(0.16))
                    : (isHovered ? (reduceTransparency ? Color.secondary.opacity(0.14) : Color.primary.opacity(0.06)) : Color.clear),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .keptoraAnimation(KeptoraDesign.animFast, value: isHovered)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        sidebarBorder(isSelected: isSelected, isHovered: isHovered),
                        lineWidth: isSelected ? 1.5 : 1.0
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredRoute = $0 ? route : nil }
        .accessibilityIdentifier("mac.sidebar.\(route.rawValue)")
        .accessibilityLabel(Text(routeBadgeCount(route).map { "\(route.localizedTitle), \($0) items" } ?? route.localizedTitle))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sidebarBorder(isSelected: Bool, isHovered: Bool) -> AnyShapeStyle {
        if reduceTransparency {
            if isSelected { return AnyShapeStyle(KeptoraDesign.accent) }
            if isHovered { return AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(0.35) : Color.black.opacity(0.22)) }
            return AnyShapeStyle(Color.clear)
        }
        if isSelected {
            return AnyShapeStyle(LinearGradient(colors: [KeptoraDesign.cyan.opacity(0.65), KeptoraDesign.accent.opacity(0.40)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        if isHovered {
            return AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(colorScheme == .dark ? 0.24 : 0.60), Color.white.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        return AnyShapeStyle(Color.clear)
    }

    private func routeBadgeCount(_ route: SidebarRoute) -> Int? {
        switch route {
        case .archive:
            return archive.scopedAssets.count > 0 ? archive.scopedAssets.count : nil
        case .exact:
            let count = archive.gallery.findingCounts[.copies] ?? 0
            return count > 0 ? count : nil
        case .similar:
            let count = archive.gallery.findingCounts[.verySimilar] ?? 0
            return count > 0 ? count : nil
        case .bursts:
            let count = archive.gallery.findingCounts[.bursts] ?? 0
            return count > 0 ? count : nil
        case .screenshots:
            let count = archive.gallery.screenshotCount
            return count > 0 ? count : nil
        case .videos:
            let count = archive.gallery.videoCount
            return count > 0 ? count : nil
        case .review:
            let count = archive.gallery.findingCounts[.review] ?? 0
            return count > 0 ? count : nil
        case .history:
            return archive.history.count > 0 ? archive.history.count : nil
        }
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        var folders: [URL] = []
        var ignoredFiles = false
        for url in urls {
            var isDirectory: ObjCBool = false
            if url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                folders.append(url)
            } else {
                // A file's parent folder is outside what the person dropped (and outside the sandbox grant).
                ignoredFiles = true
            }
        }
        if ignoredFiles { archive.error = L10n.tr("Please drop a folder to scan, not an individual file.") }
        guard !folders.isEmpty else { return }
        guard !archive.sourceControlsDisabled else {
            archive.error = L10n.tr("Wait for the current scan or cleanup to finish, then drop the folder again.")
            return
        }
        archive.connectFolders(folders)
        navigation.selectedRoute = .archive
    }

    /// Selecting the sidebar entry that is already selected applies it again (for example after
    /// filters were changed), since a route change alone would not fire.
    private func selectRoute(_ route: SidebarRoute) {
        if navigation.selectedRoute == route { applyRoute(route, force: true) }
        else { navigation.selectedRoute = route }
    }

    private func applyRoute(_ route: SidebarRoute, force: Bool = false) {
        // A route set to follow the gallery (picker, restored session) is already showing; applying it
        // again would clear the search and filters the person just chose.
        // History shows no gallery; leaving the gallery untouched returns to the same view afterwards.
        guard route != .history else { return }
        if !force, SidebarRoute.route(for: archive.galleryContext) == route { return }
        let leavingLargeVideos = archive.galleryContext.isLargestVideos && route != .videos
        archive.galleryContext.screenshotsOnly = (route == .screenshots)
        // Set after the media filter below: the gallery drops largest-first while media isn't Videos.
        defer {
            archive.galleryContext.largestFirst = (route == .videos)
            if leavingLargeVideos { archive.galleryContext.smartOrder = true }
        }
        switch route {
        case .archive:
            archive.galleryContext.finding = .all
            archive.galleryContext.quality = .all
            archive.galleryContext.media = 0
            archive.galleryContext.albumID = ""
            archive.filterScopeMessage = nil
            archive.contextChanged()
        case .exact:
            archive.openFinding(.copies)
        case .similar:
            archive.openFinding(.verySimilar)
        case .bursts:
            archive.openFinding(.bursts)
        case .screenshots:
            archive.galleryContext.search = ""
            archive.galleryContext.media = 0
            archive.galleryContext.finding = .all
            archive.galleryContext.quality = .all
            archive.galleryContext.albumID = ""
            archive.filterScopeMessage = nil
            archive.contextChanged()
        case .videos:
            // Largest first, so the videos that free the most space lead the list.
            archive.galleryContext.search = ""
            archive.galleryContext.media = 2
            archive.galleryContext.smartOrder = false
            archive.galleryContext.finding = .all
            archive.galleryContext.quality = .all
            archive.galleryContext.albumID = ""
            archive.filterScopeMessage = nil
            archive.contextChanged()
        case .review:
            archive.openFinding(.review)
        case .history:
            break
        }
    }

    @ViewBuilder
    private var proHeader: some View {
        if store.isLifetimeUnlocked {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(KeptoraDesign.success)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keptora Pro")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(KeptoraDesign.success)
                    Text("Lifetime Unlocked")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(KeptoraDesign.secondaryInk)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(KeptoraDesign.success.opacity(0.08))
            )
            .accessibilityIdentifier("mac.pro.unlockedBadge")
        } else {
            Button {
                store.presentPaywall(.settings)
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(KeptoraDesign.iconGradient)
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 26, height: 26)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Unlock Keptora Pro")
                            .font(.system(.subheadline, design: .rounded).weight(.bold))
                            .foregroundStyle(.primary)
                        // Pro lifts only the 100-item limit on selecting suggestions; say exactly that.
                        Text("Select suggestions in bulk without the 100-item limit")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(KeptoraDesign.secondaryInk)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(KeptoraDesign.secondaryInk)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            reduceTransparency
                                ? AnyShapeStyle(KeptoraDesign.elevated)
                                : AnyShapeStyle(.ultraThinMaterial.opacity(0.6))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(KeptoraDesign.borderGradient, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("mac.paywall.open")
        }
    }

    @ViewBuilder
    private var routeDetail: some View {
        switch navigation.selectedRoute {
        case .archive, .exact, .similar, .bursts, .screenshots, .videos, .review:
            MacArchiveView()
        case .history:
            CombinedCleanupHistoryView()
        }
    }
}

/// Collects the URLs of every dropped item; providers answer asynchronously and in any order.
@MainActor
private final class MacFolderDropCollector {
    private var remaining: Int
    private var urls: [URL] = []
    private let completion: ([URL]) -> Void
    init(expected: Int, completion: @escaping ([URL]) -> Void) {
        remaining = expected
        self.completion = completion
    }
    func receive(_ url: URL?) {
        if let url { urls.append(url) }
        remaining -= 1
        if remaining == 0 { completion(urls) }
    }
}
