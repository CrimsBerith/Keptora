import KeptoraCore
import SwiftUI

/// The standard Keptora ▸ Settings… window: purchase, language, support and diagnostics.
struct MacSettingsView: View {
    @EnvironmentObject private var store: StoreEntitlementController
    @EnvironmentObject private var archive: MacArchiveModel
    @AppStorage(AppStorageKeys.appLanguage) private var selectedLanguage = AppLanguage.system.rawValue
    @State private var copiedDiagnostics = false
    @State private var copiedDiagnosticsToken = 0
    @State private var isRedeemingOfferCode = false
    @State private var isConfirmingClearCache = false
    @State private var cacheCleared = false

    private var appVersionLabel: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
        return "\(Bundle.main.appVersionString) (\(build))"
    }

    var body: some View {
        Form {
            Section("Keptora Pro") {
                LabeledContent("Status") {
                    if store.isLifetimeUnlocked {
                        Label("Lifetime unlocked", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(KeptoraDesign.success)
                    } else {
                        Text("Free version active")
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        proSettingsButtons
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        proSettingsButtons
                    }
                }
                if let status = store.statusMessage {
                    Text(status).font(.footnote).foregroundStyle(KeptoraDesign.secondaryInk)
                }
            }

            Section("Language") {
                Picker("Language", selection: $selectedLanguage) {
                    ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .labelsHidden()
                .accessibilityIdentifier("mac.settings.language")
            }

            Section("Privacy") {
                LabeledContent("Photo upload") { Text("Never") }
                LabeledContent("Account") { Text("Not required") }
                LabeledContent("Analytics") { Text("None") }
                Link("Privacy Policy", destination: AppStoreConfiguration.privacyPolicyURL)
                Link("Terms of Use", destination: AppStoreConfiguration.termsOfUseURL)
            }

            Section("Maintenance") {
                Button(role: .destructive) { isConfirmingClearCache = true } label: {
                    Label("Clear Cache", systemImage: "trash")
                }
                // A running scan reads and writes the fingerprint cache.
                .disabled(archive.analyzing || archive.loading)
                .accessibilityIdentifier("mac.settings.clearCache")
                .confirmationDialog("Clear the thumbnail and scan caches?", isPresented: $isConfirmingClearCache, titleVisibility: .visible) {
                    Button("Clear Cache", role: .destructive) {
                        Task {
                            await MediaFingerprintDiskCache.shared.clear()
                            MacArchiveThumbnailCache.clearAll()
                            MacPhotosThumbnail.clearPhotoKitCache()
                            cacheCleared = true
                        }
                    }
                    Button("Cancel", role: .cancel) { /* closing the alert is the whole action */ }
                } message: {
                    Text("Your photos and decisions are not touched. Thumbnails reload as needed, and the next scan may take longer while fingerprints are recomputed.")
                }
                if cacheCleared { Label("Cache cleared.", systemImage: "checkmark.circle").font(.footnote) }
            }

            Section("Support") {
                Link("Support", destination: AppStoreConfiguration.supportURL)
                    .accessibilityIdentifier("mac.settings.support")
                HStack {
                    Button("Export Diagnostics…") { archive.exportDiagnostics() }
                        .accessibilityIdentifier("mac.settings.exportDiagnostics")
                    Button("Copy Diagnostics") {
                        archive.copyDiagnostics(); copiedDiagnostics = archive.error == nil
                        copiedDiagnosticsToken &+= 1
                        let token = copiedDiagnosticsToken
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                            // A later copy restarts the confirmation instead of being cut short.
                            if copiedDiagnosticsToken == token { copiedDiagnostics = false }
                        }
                    }
                }
                Text(copiedDiagnostics ? "Diagnostics copied." : "Diagnostics contain counts and app state only. Photos, file names and paths are not included.")
                    .font(.footnote).foregroundStyle(KeptoraDesign.secondaryInk)
                LabeledContent("Version", value: appVersionLabel)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .background(KeptoraBackdrop())
        .sheet(isPresented: store.paywallBinding(for: .settings)) {
            PaywallView().environmentObject(store)
        }
        .modifier(MacOfferCodeRedemptionModifier(isPresented: $isRedeemingOfferCode) { result in
            Task { await store.completeOfferCodeRedemption(result) }
        })
    }

    @ViewBuilder
    private var proSettingsButtons: some View {
        if !store.isLifetimeUnlocked {
            Button {
                store.presentPaywall(.settings, host: .settings)
            } label: {
                Label("View Keptora Pro", systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .tint(KeptoraDesign.accentFill)
            .accessibilityIdentifier("mac.settings.showPaywall")

            if #available(macOS 15.0, *) {
                Button("Redeem Pro Code") { isRedeemingOfferCode = true }
                    .accessibilityIdentifier("mac.settings.redeemProCode")
            } else {
                Text("On macOS 13–14, redeem on an iPhone, then restore purchases here.")
                    .font(.footnote)
                    .foregroundStyle(KeptoraDesign.secondaryInk)
            }
        }
        Button("Restore Purchases") { Task { await store.restorePurchases() } }
            .disabled(store.isWorking)
            .accessibilityIdentifier("mac.settings.restorePurchases")
    }
}
