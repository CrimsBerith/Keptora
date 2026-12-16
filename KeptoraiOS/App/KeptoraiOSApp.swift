import KeptoraCore
import SwiftUI

@main
struct KeptoraiOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = MobileKeptoraStore()
    @StateObject private var purchase = MobilePurchaseController()
    @AppStorage("Keptora.AppLanguage") private var selectedLanguage = AppLanguage.system.rawValue

    init() { MobileTips.configure() }

    private var activeLocale: Locale {
        AppLanguage(rawValue: selectedLanguage)?.locale ?? .current
    }

    var body: some Scene {
        WindowGroup {
            MobileRootView()
                .environmentObject(store)
                .environmentObject(purchase)
                .environment(\.locale, activeLocale)
                .task {
                    // As a unit-test host the app stays idle: tests build their own stores, and loading the
                    // real library here would compete with timing-sensitive tests.
                    guard !MobileKeptoraStore.isRunningUnitTests else { return }
                    async let purchaseRefresh: Void = purchase.refresh(silentOnFailure: true)
                    await store.restoreSavedSource()
                    await store.handleAppLaunchAuthorization()
                    store.startupSourcesPrepared = true
                    await purchaseRefresh
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await store.refreshPhotosAuthorization() }
                    } else if phase == .background {
                        // .inactive also fires for Control Center, banners and permission alerts.
                        store.suspendScanForBackground()
                        store.flushPendingLibrarySelection()
                    }
                }
        }
    }
}
