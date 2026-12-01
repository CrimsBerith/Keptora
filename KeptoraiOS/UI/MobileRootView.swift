import KeptoraCore
import SwiftUI

struct MobileRootView: View {
    @EnvironmentObject private var store: MobileKeptoraStore
    @EnvironmentObject private var purchase: MobilePurchaseController

    var body: some View {
        TabView(selection: $store.selectedTab) {
            NavigationStack { MobileLibraryView() }
                .tabItem { Label("Photo Library", systemImage: "photo.stack") }
                .tag(MobileTab.library)
                .accessibilityIdentifier("tab.library")
            NavigationStack { MobileCleanupHubView() }
                .tabItem { Label("Suggestions", systemImage: "sparkles.rectangle.stack") }
                .tag(MobileTab.review)
                .accessibilityIdentifier("tab.review")
            NavigationStack { MobileHistoryView() }
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(MobileTab.history)
                .accessibilityIdentifier("tab.history")
        }
        .tint(MobileKeptoraDesign.accent)
        .onAppear { presentStartupIfNeeded() }
        .onChange(of: store.startupSourcesPrepared) { _, _ in presentStartupIfNeeded() }
        .onChange(of: purchase.isUnlocked) { _, unlocked in
            if unlocked {
                store.completePendingProUnlockIfNeeded(isUnlocked: true)
            }
        }
        .sheet(item: $store.modalRoute, onDismiss: {
            store.clearPendingProUnlockIfModalClosed(isUnlocked: purchase.isUnlocked)
            presentStartupIfNeeded()
        }) { route in
            MobileModalHost(route: route)
        }
        .alert(Text(store.errorAlertParts.title), isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { DispatchQueue.main.async { store.errorMessage = nil } } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            if let detail = store.errorAlertParts.detail { Text(detail) }
        }
    }

    private func presentStartupIfNeeded() {
        guard store.startupSourcesPrepared, store.modalRoute == nil else { return }
        // Read the durable completion flags now. A dismissed sheet can invoke
        // this closure before another view's AppStorage snapshot is updated.
        let hasSeenMobileOnboarding = UserDefaults.standard.bool(forKey: "hasSeenMobileOnboarding")
        let sourceSetupCompleted = UserDefaults.standard.bool(forKey: AppStorageKeys.iOSSourceSetupCompleted)
        if !hasSeenMobileOnboarding { store.present(.onboarding) }
        else if LibraryAccessPolicy.needsStartupSetup(introductionCompleted: hasSeenMobileOnboarding, setupCompleted: sourceSetupCompleted) {
            store.present(.sourceSetup)
        }
    }
}

private struct MobileModalHost: View {
    @EnvironmentObject private var store: MobileKeptoraStore
    let route: MobileModalRoute

    @ViewBuilder
    var body: some View {
        Group {
            switch route {
            case .filePicker:
                DirectoryPicker { url in
                    store.dismissModal()
                    if let url { store.connectFolder(url) }
                }
            case .settings:
                NavigationStack { MobileSettingsView() }
            case .paywall:
                MobilePaywallView()
            case .onboarding:
                MobileOnboardingView()
                    .interactiveDismissDisabled()
            case .sourceSetup:
                NavigationStack { MobileSourceLibraryView(isStartupSetup: true) }
            }
        }
        .alert(Text(store.errorAlertParts.title), isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { DispatchQueue.main.async { store.errorMessage = nil } } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            if let detail = store.errorAlertParts.detail { Text(detail) }
        }
    }
}

extension MobileKeptoraStore {
    /// Error alerts lead with what happened (the message's first sentence) instead of a generic title.
    var errorAlertParts: (title: String, detail: String?) { AlertText.split(errorMessage ?? "") }
}
